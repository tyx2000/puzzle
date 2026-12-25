import AppKit

/// The views the Git panel draws with: one cell per row kind, the flat tab
/// strip above the list, and the table/scroll subclasses that carry the
/// panel's borders and row geometry.
///
/// Split out of `GitPanelViewController` because none of it touches the
/// panel's state — they are handed what to draw and draw it — and the
/// controller is easier to read without 500 lines of drawing under it.

/// One commit on one line: graph (where the surface uses one), refs pointing
/// exactly at it, id (in the Git panel), the message, who made it and when.
final class GitCommitCell: DrawnSidebarCell, NSViewToolTipOwner {
    private var subject = ""
    private var author = ""
    /// The name as Git has it, without the ↑ an unpushed commit carries.
    private var commitAuthor = ""
    /// The row's whole text, when the last draw had to cut any of it short;
    /// nil when it all fit.
    private var cutShort: String?
    private var date = ""
    private(set) var commitID = ""
    private var timePointer: NSPoint?
    private var timeActionRect = NSRect.zero {
        didSet {
            if timeActionRect != oldValue { window?.invalidateCursorRects(for: self) }
        }
    }
    private var showsID = true
    private(set) var detailFields: [CommitDetailView.Field] = []
    private var detailAccent: NSColor = Theme.cursor
    private var detailDelay: DispatchWorkItem?
    private var detailDismissal: DispatchWorkItem?
    private(set) var detailView: CommitDetailView?
    private var detailPanel: UnfoldingPopoverPanel?
    private var detailObservers: [NSObjectProtocol] = []
    private var detailEventMonitor: Any?
    private static weak var activeDetailOwner: GitCommitCell?

    static func isPointerOverActiveDetailPanel(in window: NSWindow?) -> Bool {
        guard let window,
              let owner = activeDetailOwner,
              owner.window === window,
              let panel = owner.detailPanel, panel.isShown else { return false }
        let rect = panel.targetFrame.isEmpty ? panel.frame : panel.targetFrame
        return rect.contains(Pointer.location)
    }

    deinit {
        detailDelay?.cancel()
        detailDelay = nil
        detailDismissal?.cancel()
        detailDismissal = nil
        if let detailEventMonitor { NSEvent.removeMonitor(detailEventMonitor) }
        detailEventMonitor = nil
        detailObservers.forEach { NotificationCenter.default.removeObserver($0) }
        detailObservers.removeAll()
        if Self.activeDetailOwner === self { Self.activeDetailOwner = nil }
        detailPanel?.close()
        detailPanel = nil
    }

    private var metaColor = NSColor.clear
    private var subjectColor = Theme.foreground
    private var graphRow: GitHistoryGraph.Row?
    private var graphWidth: CGFloat = 0
    private var refDecorations: [GitService.Commit.RefLabel] = []
    private var currentBranch: String?
    /// Between every column in the row.
    static let columnGap: CGFloat = 15

    /// Where the last draw put each column, so the gaps between them can be
    /// measured rather than eyeballed.
    private(set) var drawnHashRectForTesting: NSRect = .zero
    private(set) var drawnSubjectXForTesting: CGFloat = 0
    private(set) var drawnSubjectRectForTesting: NSRect = .zero
    private(set) var drawnAuthorRectForTesting: NSRect = .zero
    private(set) var drawnDateRectForTesting: NSRect = .zero
    private(set) var drawnGraphRectForTesting: NSRect = .zero
    private(set) var drawnRefRectsForTesting: [NSRect] = []

    /// Preserve the hash and a readable message beside the graph, accounting
    /// for leadingAndTrailing's 60% metadata budget and the hash's 25% cap.
    static func minimumWidth(for commits: [GitService.Commit], graphWidth: CGFloat) -> CGFloat {
        func width(_ text: String) -> CGFloat {
            guard !text.isEmpty else { return 0 }
            return ceil((text as NSString).size(withAttributes: [.font: Theme.uiFont(9.5)]).width) + 2
        }
        let textWidth = commits.reduce(CGFloat(60)) { widest, commit in
            let idWidth = width(commit.shortHash)
            let refsWidth = GitRefLabelsDrawing.width(commit.refDecorations)
            let metadata = width(commit.absoluteDate) + columnGap
                + min(30, width(commit.author))
            let body = max(ceil(metadata / 0.6), metadata + columnGap + 60)
            let refsGap = refsWidth > 0 ? columnGap : 0
            return max(widest, max(idWidth * 4,
                                   refsWidth + refsGap + idWidth + columnGap + body))
        }
        return 16 + graphWidth + textWidth
    }

    /// `showsID` puts the commit's id ahead of the message, which is what
    /// names it to Git. The Git panel's list has the width for it; the history
    /// under a project's changes reads message, name and time.
    /// `inherited` is a commit the branch was started on rather than one of
    /// its own: drawn a step back, so the branch's own work reads first.
    func configure(commit: GitService.Commit, pending: Bool, showsID: Bool = true,
                   graphRow: GitHistoryGraph.Row? = nil, graphWidth: CGFloat = 0,
                   inherited: Bool = false, currentBranch: String? = nil) {
        closeDetailsImmediately()
        self.showsID = showsID
        detailFields = showsID ? [] : CommitDetailView.fields(for: commit, pending: pending)
        detailAccent = Theme.cursor
        updateToolTip()
        self.currentBranch = currentBranch
        self.graphRow = graphRow
        self.graphWidth = graphWidth
        refDecorations = commit.refDecorations
        if commitID != commit.shortHash {
            timePointer = nil
            timeActionRect = .zero
        }
        commitID = commit.shortHash
        subject = commit.subject
        // The name gives way before the timestamp does: a truncated name still
        // reads, a truncated date does not.
        author = pending ? "↑  " + commit.author : commit.author
        commitAuthor = commit.author
        date = commit.absoluteDate
        // Unpushed commits are the reason Push is enabled, so they still have
        // to be tellable apart at a glance — the arrow rides with the metadata
        // rather than taking room from the subject.
        metaColor = pending ? Theme.cursor : (inherited ? Theme.gutter : Theme.dimText)
        subjectColor = inherited ? Theme.dimText : Theme.foreground
        // A tip only over a row the column cut short: one over every row is
        // only something that follows the pointer down the list, but a row
        // that lost part of its message has more to say than it shows.
        cutShort = nil
        let graphDescription = graphRow.map {
            "\($0.isHead ? "HEAD, " : "")\($0.isMerge ? "Merge, " : "")"
        } ?? ""
        let refsDescription = refDecorations.isEmpty
            ? "" : "Refs \(refDecorations.map(\.name).joined(separator: ", ")), "
        exposeToAccessibility(graphDescription + refsDescription
                                + "\(pending ? "Unpushed " : "")commit \(commit.shortHash), "
                                + "\(commit.subject), \(commit.author), \(commit.absoluteDate)")
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        NSGraphicsContext.saveGraphicsState()
        bounds.clip()
        defer { NSGraphicsContext.restoreGraphicsState() }
        drawnHashRectForTesting = .zero
        drawnGraphRectForTesting = .zero
        drawnRefRectsForTesting = []
        if let graphRow, graphWidth > 0 {
            let graphRect = NSRect(x: 8, y: 0,
                                   width: graphWidth - GitHistoryGraphDrawing.trailingGap,
                                   height: bounds.height)
            GitHistoryGraphDrawing.draw(graphRow, in: graphRect)
            drawnGraphRectForTesting = graphRect
        }
        var content = NSRect(x: 8 + graphWidth, y: 0,
                             width: max(0, bounds.width - 16 - graphWidth),
                             height: bounds.height)
        var refsCut = !showsID && !refDecorations.isEmpty
        var idCut = false
        if showsID, !refDecorations.isEmpty, content.width > 0 {
            let naturalWidth = GitRefLabelsDrawing.width(refDecorations,
                                                         currentBranch: currentBranch)
            // Refs identify the commit, but on a narrow project sidebar they
            // must not erase the subject. The horizontal Git history can grow
            // to its minimum width and normally renders every label in full.
            let available = min(naturalWidth, floor(content.width * 0.42))
            refsCut = available < naturalWidth
            drawnRefRectsForTesting = GitRefLabelsDrawing.draw(
                refDecorations,
                in: NSRect(x: content.minX, y: content.minY,
                           width: available, height: content.height),
                currentColor: Theme.cursor, currentBranch: currentBranch)
            if !drawnRefRectsForTesting.isEmpty {
                let used = drawnRefRectsForTesting.last!.maxX - content.minX
                let taken = used + Self.columnGap
                content = NSRect(x: content.minX + taken, y: content.minY,
                                 width: max(0, content.width - taken), height: content.height)
            }
        }
        if showsID, !commitID.isEmpty {
            let idFont = Theme.uiFont(9.5)
            // A quarter at most: the message is what the row is read for.
            let idNatural = ceil((commitID as NSString).size(withAttributes: [.font: idFont]).width)
            let idWidth = min(idNatural + 2, floor(content.width * 0.25))
            idCut = idNatural > idWidth
            let box = NSRect(x: content.minX, y: content.minY,
                             width: idWidth, height: content.height)
            drawnHashRectForTesting = box
            SidebarCellDrawing.text(
                commitID, font: idFont, color: Theme.dimText,
                baseline: SidebarCellDrawing.centeredBaseline(for: Theme.uiFont(11), in: content),
                in: box, lineBreak: .byClipping)
            let taken = idWidth + Self.columnGap
            content = NSRect(x: content.minX + taken, y: content.minY,
                             width: max(0, content.width - taken), height: content.height)
        }
        drawnSubjectXForTesting = content.minX
        let metaFont = Theme.uiFont(9.5)
        let subjectFont = Theme.uiFont(11)
        let gap: CGFloat = showsID ? Self.columnGap : 4
        let compactDate = date.count >= 11 && date.dropFirst(4).first == "-"
            ? String(date.dropFirst(5)) : date
        // Adapt to the column width. Also check the
        // measured date, since UI font scaling can make it wider.
        let budget = floor(content.width * (showsID ? 0.6 : 0.68))
        func fits(_ stamp: String) -> Bool {
            let width = ceil((stamp as NSString).size(withAttributes: [.font: metaFont]).width) + 2
            return width + (author.isEmpty ? 0 : gap + 24) <= budget
        }
        let drawnDate: String
        if (showsID || bounds.width >= 285) && fits(date) {
            drawnDate = date
        } else if (showsID || bounds.width >= 205) && fits(compactDate) {
            drawnDate = compactDate
        } else {
            drawnDate = ""
        }
        let drawnAuthor = drawnDate.isEmpty ? "" : author
        let metadataCompacted = drawnDate != date || drawnAuthor != author
        let drawn = SidebarCellDrawing.leadingAndTrailing(
            leading: subject, leadingFont: subjectFont, leadingColor: subjectColor,
            trailing: drawnAuthor, trailingFont: metaFont, trailingColor: metaColor,
            trailingPinned: drawnDate, in: content, gap: gap,
            trailingShare: showsID ? 0.6 : 0.68,
            drawPinnedBackground: drawTimeAction)
        if drawn.pinned.isEmpty { timeActionRect = .zero }
        drawnSubjectRectForTesting = drawn.leading
        drawnAuthorRectForTesting = drawn.trailing
        drawnDateRectForTesting = drawn.pinned

        func cut(_ text: String, _ font: NSFont, _ box: NSRect) -> Bool {
            !text.isEmpty
                && ceil((text as NSString).size(withAttributes: [.font: font]).width) > box.width + 0.5
        }
        let anyCut = refsCut || idCut || metadataCompacted
            || cut(subject, subjectFont, drawn.leading)
            || cut(drawnAuthor, metaFont, drawn.trailing)
            || cut(drawnDate, metaFont, drawn.pinned)
        cutShort = showsID && anyCut ? fullText : nil
    }

    private var isTimeActionHovered: Bool {
        timePointer.map(isTimeAction(at:)) ?? false
    }

    func isTimeAction(at point: NSPoint) -> Bool {
        timeActionRect.contains(point)
    }

    func updateTimeHover(at point: NSPoint?) {
        let wasHovered = isTimeActionHovered
        timePointer = point
        if wasHovered != isTimeActionHovered { needsDisplay = true }
    }

    private func drawTimeAction(in dateRect: NSRect) {
        timeActionRect = commitID.isEmpty || dateRect.isEmpty
            ? .zero : bounds.intersection(dateRect.insetBy(dx: -4, dy: 1))
        guard isTimeActionHovered else { return }
        Theme.activeRow.setFill()
        Theme.rowHighlightPath(in: timeActionRect).fill()
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        if !timeActionRect.isEmpty { addCursorRect(timeActionRect, cursor: .pointingHand) }
    }

    /// Message; then id, name and time; then the branches, if any.
    private var fullText: String {
        let meta = [commitID, commitAuthor, date]
            .filter { !$0.isEmpty }.joined(separator: " · ")
        var lines = [subject, meta]
        if !refDecorations.isEmpty { lines.append(refDecorations.map(\.name).joined(separator: ", ")) }
        return lines.joined(separator: "\n")
    }

    /// The tip covers the whole row, and asks what to say only when it is
    /// about to show — after the row has been drawn at the width it has.
    override func setFrameSize(_ newSize: NSSize) {
        if frame.size != newSize {
            timeActionRect = .zero
            closeDetailsImmediately()
        }
        super.setFrameSize(newSize)
        updateToolTip()
    }

    private func updateToolTip() {
        removeAllToolTips()
        if showsID { addToolTip(bounds, owner: self, userData: nil) }
    }

    func scheduleDetails() {
        detailDismissal?.cancel()
        detailDismissal = nil
        guard !showsID, detailDelay == nil, detailPanel?.isShown != true else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.detailDelay = nil
            guard let window = self.window, window.isKeyWindow,
                  self.visibleRect.contains(self.convert(window.pointerLocation, from: nil)),
                  !self.isHiddenOrHasHiddenAncestor, !DividerGrip.isLit(in: window),
                  !PuzzleScroller.isDragging else { return }
            self.showDetails()
        }
        detailDelay = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.38, execute: work)
    }

    func showDetails() {
        guard let window, let host = window.contentView, !detailFields.isEmpty else { return }
        if let previous = Self.activeDetailOwner, previous !== self {
            previous.closeDetailsImmediately()
        }
        closeDetailsImmediately()
        let area = host.bounds.insetBy(dx: 8, dy: 8)
        guard area.width > 160, area.height > 80 else { return }
        let row = convert(bounds, to: host)
        let room = area.maxX - row.maxX - 6
        let width = min(400, room >= 300 ? room : area.width)
        let detail = CommitDetailView(fields: detailFields, width: width,
                                      maxHeight: area.height, accent: detailAccent)
        detail.onPointerEntered = { [weak self] in
            self?.detailDismissal?.cancel()
            self?.detailDismissal = nil
        }
        detail.onPointerExited = { [weak self] in
            self?.scheduleDetailDismissal()
        }
        if let copyOverride = detailCopyHandlerForTesting {
            detail.onCopy = copyOverride
        }
        let height = detail.frame.height
        var x = row.maxX + 6
        var y = host.isFlipped ? row.minY : row.maxY - height
        var opensDownward = true
        if room < width {
            x = row.minX
            if host.isFlipped {
                if area.maxY - row.maxY >= height + 4 {
                    y = row.maxY + 4
                    opensDownward = true
                } else {
                    y = row.minY - height - 4
                    opensDownward = false
                }
            } else {
                if row.minY - area.minY >= height + 4 {
                    y = row.minY - height - 4
                    opensDownward = true
                } else {
                    y = row.maxY + 4
                    opensDownward = false
                }
            }
        }
        let localOrigin = NSPoint(x: min(max(area.minX, x), area.maxX - width),
                                  y: min(max(area.minY, y), area.maxY - height))
        let localRect = NSRect(origin: localOrigin, size: detail.frame.size)
        let screenRect = window.convertToScreen(host.convert(localRect, to: nil))

        let panel = detailPanel ?? UnfoldingPopoverPanel(interactive: true)
        detailPanel = panel
        detailView = detail
        Self.activeDetailOwner = self
        panel.onClose = { [weak self, weak detail] in
            detail?.removeFromSuperview()
            guard let self else { return }
            if self.detailView === detail { self.detailView = nil }
            if Self.activeDetailOwner === self { Self.activeDetailOwner = nil }
        }
        startDetailObservers(window)
        panel.show(detail, frame: screenRect, opensDownward: opensDownward, in: window)
    }

    private func isPointerOverRowOrDetails() -> Bool {
        let screenPoint = Pointer.location
        if let panel = detailPanel, panel.isShown {
            let panelRect = panel.targetFrame.isEmpty ? panel.frame : panel.targetFrame
            if panelRect.contains(screenPoint) { return true }
        }
        if let window, !isHiddenOrHasHiddenAncestor {
            let rowScreen = window.convertToScreen(convert(visibleRect, to: nil))
            if !rowScreen.isEmpty, rowScreen.contains(screenPoint) { return true }
        }
        return false
    }

    func scheduleDetailDismissal() {
        detailDelay?.cancel()
        detailDelay = nil
        guard let detailPanel, detailPanel.isShown else { return }
        detailDismissal?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.detailDismissal = nil
            guard self.detailPanel?.isShown == true else { return }
            if self.isPointerOverRowOrDetails() { return }
            self.dismissDetails()
        }
        detailDismissal = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.22, execute: work)
    }

    private func startDetailObservers(_ owner: NSWindow) {
        stopDetailObservers()
        detailEventMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown]
        ) { [weak self] event in
            guard let self, let panel = self.detailPanel, panel.isShown else { return event }
            if event.type == .keyDown {
                if event.keyCode == 53 {
                    self.dismissDetails()
                    return nil
                }
                return event
            }
            if event.window !== panel {
                self.dismissDetails()
            }
            return event
        }
        let center = NotificationCenter.default
        for name in [NSWindow.didResignKeyNotification, NSWindow.didResizeNotification,
                     NSWindow.willCloseNotification] {
            detailObservers.append(center.addObserver(forName: name, object: owner, queue: .main) {
                [weak self] _ in self?.closeDetailsImmediately()
            })
        }
        detailObservers.append(center.addObserver(forName: NSApplication.didResignActiveNotification,
                                                  object: nil, queue: .main) {
            [weak self] _ in self?.closeDetailsImmediately()
        })
        if let clip = enclosingScrollView?.contentView {
            detailObservers.append(center.addObserver(forName: NSView.boundsDidChangeNotification,
                                                      object: clip, queue: .main) {
                [weak self] _ in self?.closeDetailsImmediately()
            })
        }
    }

    private func stopDetailObservers() {
        if let detailEventMonitor { NSEvent.removeMonitor(detailEventMonitor) }
        detailEventMonitor = nil
        detailObservers.forEach { NotificationCenter.default.removeObserver($0) }
        detailObservers.removeAll()
    }

    @objc func dismissDetails() {
        detailDelay?.cancel()
        detailDelay = nil
        detailDismissal?.cancel()
        detailDismissal = nil
        stopDetailObservers()
        guard let detailPanel, detailPanel.isPresented else {
            if Self.activeDetailOwner === self { Self.activeDetailOwner = nil }
            detailView = nil
            return
        }
        detailPanel.dismiss()
    }

    func closeDetailsImmediately() {
        detailDelay?.cancel()
        detailDelay = nil
        detailDismissal?.cancel()
        detailDismissal = nil
        stopDetailObservers()
        if Self.activeDetailOwner === self { Self.activeDetailOwner = nil }
        let closingView = detailView
        detailView = nil
        detailPanel?.close()
        closingView?.removeFromSuperview()
    }

    override func viewDidHide() {
        super.viewDidHide()
        closeDetailsImmediately()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { closeDetailsImmediately() }
    }

    override func viewWillMove(toSuperview newSuperview: NSView?) {
        if newSuperview == nil { closeDetailsImmediately() }
        super.viewWillMove(toSuperview: newSuperview)
    }

    var detailPanelForTesting: UnfoldingPopoverPanel? { detailPanel }
    var detailCopyHandlerForTesting: ((String) -> Void)?

    func view(_ view: NSView, stringForToolTip tag: NSView.ToolTipTag,
              point: NSPoint, userData data: UnsafeMutableRawPointer?) -> String {
        isTimeAction(at: point) ? "Copy Commit ID" : cutShort ?? ""
    }

    var subjectForTesting: String { subject }
    var metaForTesting: String { "\(author)  ·  \(date)" }
    var toolTipForTesting: String {
        showsID ? view(self, stringForToolTip: 0, point: .zero, userData: nil)
            : detailFields.map(\.value).joined(separator: "\n")
    }
    var graphWidthForTesting: CGFloat { graphWidth }
    var graphRowForTesting: GitHistoryGraph.Row? { graphRow }
    var refLabelsForTesting: [String] { refDecorations.map(\.name) }
    /// What the pills say, which can be shorter than the refs they are.
    var refTextsForTesting: [String] {
        refDecorations.map { GitRefLabelsDrawing.text(for: $0, currentBranch: currentBranch) }
    }
    var isInheritedForTesting: Bool { subjectColor == Theme.dimText }
    var timeActionRectForTesting: NSRect { timeActionRect }
    var timeActionHoveredForTesting: Bool { isTimeActionHovered }
}

/// Where the history under a project's changes stops being the branch's own:
/// a rule, named for the branch it was started from, above the first of that
/// branch's commits. A click folds those commits away under it, the way a
/// folder closes in the tree, and the chevron says which way it is.
final class GitBranchBaseCell: DrawnSidebarCell {
    private var label = ""
    private var folded = false
    private(set) var drawnRuleRectForTesting: NSRect = .zero

    func configure(base name: String, folded: Bool = false) {
        label = "Branched from \(name)"
        self.folded = folded
        exposeToAccessibility(label + (folded ? ", folded" : ""))
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let font = Theme.uiFont(9.5)
        let chevronSize: CGFloat = 10
        SidebarCellDrawing.image(
            Theme.symbol(folded ? "chevron.right" : "chevron.down", pointSize: 8),
            tint: Theme.dimText,
            in: NSRect(x: 8, y: floor((bounds.height - chevronSize) / 2),
                       width: chevronSize, height: chevronSize))
        let leading = 8 + chevronSize + 6
        let content = NSRect(x: leading, y: 0, width: max(0, bounds.width - leading - 8),
                             height: bounds.height)
        // The name gives way before the rule disappears entirely.
        let textWidth = min(ceil((label as NSString).size(withAttributes: [.font: font]).width) + 2,
                            floor(content.width * 0.7))
        let box = NSRect(x: content.minX, y: 0, width: textWidth, height: bounds.height)
        SidebarCellDrawing.text(label, font: font, color: Theme.dimText,
                                baseline: SidebarCellDrawing.centeredBaseline(for: Theme.uiFont(11),
                                                                              in: content),
                                in: box)
        let ruleX = box.maxX + 8
        drawnRuleRectForTesting = .zero
        guard ruleX < content.maxX else { return }
        let rule = NSRect(x: ruleX, y: floor(bounds.midY), width: content.maxX - ruleX, height: 1)
        Theme.lineHighlight.setFill()
        rule.fill()
        drawnRuleRectForTesting = rule
    }

    var labelForTesting: String { label }
    var isFoldedForTesting: Bool { folded }
}

final class GitHistoryFileCell: GitFileActionCell {
    private var status = ""
    private var name = ""
    private var folder = ""
    private var statusColor = NSColor.clear
    private var graphLanes: [GitHistoryGraph.Lane] = []
    private var graphWidth: CGFloat = 0
    func configure(file: GitService.CommitFile, directory: URL?,
                   graphLanes: [GitHistoryGraph.Lane] = [], graphWidth: CGFloat = 0,
                   openFile: @escaping (URL) -> Void) {
        self.graphLanes = graphLanes
        self.graphWidth = graphWidth
        status = file.status
        statusColor = GitPanelViewController.statusColor(file.status)
        name = (file.path as NSString).lastPathComponent
        folder = (file.path as NSString).deletingLastPathComponent
        toolTip = file.path
        exposeToAccessibility("\(file.status), \(file.path)")
        // History describes an old commit; opening the source means its
        // current working-tree file. Deleted paths and submodules have no
        // source file to open. Always replace a recycled cell's callback.
        onOpenFile = nil
        if let url = directory?.appendingPathComponent(file.path), Self.isSourceFile(url) {
            onOpenFile = { [weak self] in
                // The file may have disappeared since this row was drawn.
                guard Self.isSourceFile(url) else {
                    self?.onOpenFile = nil
                    return
                }
                openFile(url)
            }
        }
        needsDisplay = true
    }

    private static func isSourceFile(_ url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory)
            && !isDirectory.boolValue
    }
    override func draw(_ dirtyRect: NSRect) {
        NSGraphicsContext.saveGraphicsState()
        bounds.clip()
        defer { NSGraphicsContext.restoreGraphicsState() }
        if graphWidth > 0 {
            GitHistoryGraphDrawing.drawContinuation(graphLanes,
                in: NSRect(x: 8, y: 0,
                           width: graphWidth - GitHistoryGraphDrawing.trailingGap,
                           height: bounds.height))
        }
        // Indent beneath the commit text, leaving the graph lanes connected.
        SidebarCellDrawing.text(status, font: Theme.uiFont(10), color: statusColor,
                                in: NSRect(x: 18 + graphWidth, y: 0,
                                           width: 14, height: bounds.height),
                                alignment: .center)
        let textX: CGFloat = 38 + graphWidth
        let nameBox = NSRect(x: textX, y: 0,
                             width: max(0, bounds.width - textX - 6 - actionsWidth),
                             height: bounds.height)
        drawnNameRectForTesting = nameBox
        SidebarCellDrawing.primaryAndSecondary(
            primary: name, primaryFont: Theme.uiFont(11), primaryColor: Theme.foreground,
            secondary: folder, secondaryFont: Theme.uiFont(9.5), secondaryColor: Theme.dimText,
            in: nameBox)
        drawActions()
    }

    private(set) var drawnNameRectForTesting: NSRect = .zero
    var graphLanesForTesting: [GitHistoryGraph.Lane] { graphLanes }
    var graphWidthForTesting: CGFloat { graphWidth }
}

/// Test seam: the row type is private, so expose a probe that builds one.
final class GitChangeCellProbe: NSView {
    private let cell = GitChangeCell()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        addSubview(cell)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        cell.frame = bounds
        cell.layoutSubtreeIfNeeded()
    }

    func configureProbe(path: String) {
        cell.configure(entry: GitService.Status.Entry(code: " M", path: path, originalPath: nil))
    }

    var nameForTesting: String { cell.nameForTesting }
}

/// What a changed file's row offers at its trailing edge.
enum ChangeRowAction: CaseIterable {
    /// Put the file back the way it was committed.
    case discard
    /// Open the file itself, rather than the diff a click on the row shows.
    case open

    var symbolName: String {
        switch self {
        case .discard: return "arrow.uturn.backward"
        // A page: the file itself, as against the diff a click on the row
        // shows.
        case .open: return "doc.text"
        }
    }
    var label: String {
        switch self {
        case .discard: return "Discard changes"
        case .open: return "Open file"
        }
    }
}

/// A cell that is told when the pointer is on its row, so it can show what it
/// offers only then.
protocol RowHoverAware: AnyObject {
    var isRowHovered: Bool { get set }
}

/// Shared drawing and hit testing for the trailing file actions in Changes
/// and History. History only supplies open; Changes also supplies discard.
class GitFileActionCell: DrawnSidebarCell, RowHoverAware {
    /// Unset actions are not drawn, including after a cell is reused.
    var onDiscard: (() -> Void)? { didSet { actionsChanged() } }
    var onOpenFile: (() -> Void)? { didSet { actionsChanged() } }

    private func actionsChanged() {
        hoveredAction = nil
        needsDisplay = true
        window?.invalidateCursorRects(for: self)
    }

    /// Both actions appear with the pointer and go with it: a row that showed
    /// them always would put two marks against every name in the list.
    var isRowHovered = false {
        didSet {
            guard isRowHovered != oldValue else { return }
            if !isRowHovered { hoveredAction = nil }
            needsDisplay = true
            window?.invalidateCursorRects(for: self)
        }
    }
    private var hoveredAction: ChangeRowAction?
    private var actionTracking: NSTrackingArea?

    /// The hit area of one action, and the mark drawn inside it.
    static let actionSize: CGFloat = 20
    static let actionGlyph: CGFloat = 13
    static let actionGap: CGFloat = 2
    static let actionInset: CGFloat = 6

    private var shownActions: [ChangeRowAction] {
        guard isRowHovered else { return [] }
        return ChangeRowAction.allCases.filter { action in
            switch action {
            case .discard: return onDiscard != nil
            case .open: return onOpenFile != nil
            }
        }
    }

    /// The room the actions take at the trailing edge, nothing when none show.
    var actionsWidth: CGFloat {
        let count = CGFloat(shownActions.count)
        guard count > 0 else { return 0 }
        return count * Self.actionSize + (count - 1) * Self.actionGap + Self.actionInset
    }

    /// Where an action sits, from the trailing edge inwards in the order they
    /// are listed. `.zero` when it is not being shown.
    func rect(of action: ChangeRowAction) -> NSRect {
        let shown = shownActions
        guard let place = shown.firstIndex(of: action) else { return .zero }
        let fromEnd = CGFloat(shown.count - 1 - place)
        let x = bounds.maxX - Self.actionInset - Self.actionSize
            - fromEnd * (Self.actionSize + Self.actionGap)
        return NSRect(x: x, y: ((bounds.height - Self.actionSize) / 2).rounded(),
                      width: Self.actionSize, height: Self.actionSize)
    }

    func drawActions() {
        for action in shownActions { draw(action) }
    }

    private func draw(_ action: ChangeRowAction) {
        let box = rect(of: action)
        let lit = hoveredAction == action
        if lit {
            Theme.activeRow.setFill()
            NSBezierPath(roundedRect: box, xRadius: 4, yRadius: 4).fill()
        }
        let glyph = NSRect(x: box.midX - Self.actionGlyph / 2,
                           y: box.midY - Self.actionGlyph / 2,
                           width: Self.actionGlyph, height: Self.actionGlyph)
        SidebarCellDrawing.image(
            Theme.symbol(action.symbolName, accessibilityDescription: action.label,
                         pointSize: 11),
            tint: lit ? Theme.foreground : Theme.dimText, in: glyph)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let actionTracking { removeTrackingArea(actionTracking) }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .mouseMoved, .activeInKeyWindow, .inVisibleRect],
            owner: self, userInfo: nil)
        addTrackingArea(area)
        actionTracking = area
    }

    override func mouseMoved(with event: NSEvent) {
        setHoveredAction(at: convert(event.locationInWindow, from: nil))
    }

    override func mouseExited(with event: NSEvent) {
        setHoveredAction(at: nil)
    }

    private func setHoveredAction(at point: NSPoint?) {
        let next = point.flatMap { location in
            shownActions.first { rect(of: $0).contains(location) }
        }
        guard next != hoveredAction else { return }
        hoveredAction = next
        needsDisplay = true
    }

    /// What the last `resetCursorRects` claimed, so a test can hold the
    /// actions to the hand that says they can be clicked.
    private(set) var cursorRectsForTesting: [NSRect] = []

    override func resetCursorRects() {
        super.resetCursorRects()
        // Only while they are there to be clicked.
        cursorRectsForTesting = shownActions.map { rect(of: $0) }
        for box in cursorRectsForTesting {
            addCursorRect(box, cursor: .pointingHand)
        }
    }

    override func mouseDown(with event: NSEvent) {
        // Anywhere but an action is the row's own click, which shows the diff.
        if !performAction(at: event.locationInWindow) { super.mouseDown(with: event) }
    }

    /// Runs the action drawn at a point in the window, if one is there.
    ///
    /// The list calls this from its own `mouseDown`: in a key window a click
    /// on a row's plain views goes to the list, which selects the row with
    /// it, and never reaches the cell — so a click on discard or open showed
    /// the diff instead.
    @discardableResult
    func performAction(at windowPoint: NSPoint) -> Bool {
        let point = convert(windowPoint, from: nil)
        guard let action = shownActions.first(where: { rect(of: $0).contains(point) }) else {
            return false
        }
        perform(action)
        return true
    }

    private func perform(_ action: ChangeRowAction) {
        performedActionForTesting = action
        switch action {
        case .discard: onDiscard?()
        case .open: onOpenFile?()
        }
    }

    /// Where an action is drawn, and whether it is lit under the pointer.
    func actionRectForTesting(_ action: ChangeRowAction) -> NSRect { rect(of: action) }
    var hoveredActionForTesting: ChangeRowAction? { hoveredAction }
    func moveMouseForTesting(to point: NSPoint?) { setHoveredAction(at: point) }
    /// A click at a point in the cell, through the mouse-down a real one
    /// arrives as. Answers with the action it ran, if any.
    @discardableResult
    func clickForTesting(at point: NSPoint) -> ChangeRowAction? {
        performedActionForTesting = nil
        guard let event = NSEvent.mouseEvent(
            with: .leftMouseDown, location: convert(point, to: nil),
            modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window?.windowNumber ?? 0, context: nil,
            eventNumber: 0, clickCount: 1, pressure: 1) else { return nil }
        mouseDown(with: event)
        return performedActionForTesting
    }
    private(set) var performedActionForTesting: ChangeRowAction?
}

final class GitChangeCell: GitFileActionCell {
    private var status = ""
    private var icon: SidebarIcon?
    private var name = ""
    private var folder = ""
    private var statusColor = NSColor.clear
    private var additions: Int?
    private var deletions: Int?

    func configure(entry: GitService.Status.Entry) {
        icon = .file(URL(fileURLWithPath: entry.path))
        status = entry.displayCode
        statusColor = entry.isUntracked ? Theme.green : Theme.yellow
        additions = entry.additions
        deletions = entry.deletions
        name = (entry.path as NSString).lastPathComponent
        folder = (entry.path as NSString).deletingLastPathComponent
        toolTip = entry.path
        exposeToAccessibility("Automatically staged \(entry.displayCode), \(entry.path)")
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        SidebarCellDrawing.text(status, font: Theme.uiFont(10), color: statusColor,
                                in: NSRect(x: 6, y: 0, width: 18, height: bounds.height),
                                alignment: .center)
        let statsFont = NSFont.monospacedDigitSystemFont(ofSize: Theme.uiFont(9.5).pointSize,
                                                         weight: .medium)
        let addText = (additions ?? 0) > 0 ? "+\(additions!)" : ""
        let delText = (deletions ?? 0) > 0 ? "-\(deletions!)" : ""
        let addWidth = addText.isEmpty ? 0 : ceil((addText as NSString).size(withAttributes: [.font: statsFont]).width) + 1
        let delWidth = delText.isEmpty ? 0 : ceil((delText as NSString).size(withAttributes: [.font: statsFont]).width) + 1
        let statsGap: CGFloat = (!addText.isEmpty && !delText.isEmpty) ? 4 : 0
        let statsTotalWidth = addWidth + statsGap + delWidth
        let trailingActionSpan = actionsWidth > 0 ? actionsWidth + 4 : 8
        let showIconWithStats = bounds.width - trailingActionSpan - statsTotalWidth >= 92
        let candidateNameX: CGFloat = showIconWithStats ? 44 : 24
        let maxNameWithStats = bounds.width - candidateNameX - trailingActionSpan - statsTotalWidth - 6
        let showStats = statsTotalWidth > 0 && maxNameWithStats >= 16
        showsStatsForTesting = showStats
        let showIcon = showStats ? showIconWithStats : (bounds.width - trailingActionSpan >= 92)
        if showIcon {
            SidebarCellDrawing.icon(icon, in: NSRect(
                x: 26, y: floor((bounds.height - 13) / 2), width: 13, height: 13))
        }
        let nameX: CGFloat = showIcon ? 44 : 24
        let reservedRight = trailingActionSpan + (showStats ? statsTotalWidth + 6 : 0)

        let nameBox = NSRect(x: nameX, y: 0, width: max(0, bounds.width - nameX - reservedRight),
                             height: bounds.height)
        drawnNameRectForTesting = nameBox
        SidebarCellDrawing.primaryAndSecondary(
            primary: name, primaryFont: Theme.uiFont(11), primaryColor: Theme.foreground,
            secondary: folder, secondaryFont: Theme.uiFont(9.5), secondaryColor: Theme.dimText,
            in: nameBox, gap: 5, primaryLineBreak: .byTruncatingMiddle)

        if showStats {
            let baseline = SidebarCellDrawing.centeredBaseline(for: Theme.uiFont(11), in: bounds)
            var statRight = bounds.width - trailingActionSpan
            if !delText.isEmpty {
                let delRect = NSRect(x: statRight - delWidth, y: 0, width: delWidth, height: bounds.height)
                SidebarCellDrawing.text(delText, font: statsFont, color: Theme.diffRemovedText,
                                        baseline: baseline, in: delRect, alignment: .right)
                statRight = delRect.minX - statsGap
            }
            if !addText.isEmpty {
                let addRect = NSRect(x: statRight - addWidth, y: 0, width: addWidth, height: bounds.height)
                SidebarCellDrawing.text(addText, font: statsFont, color: Theme.diffAddedText,
                                        baseline: baseline, in: addRect, alignment: .right)
            }
        }
        drawActions()
    }

    var nameForTesting: String { name }
    private(set) var showsStatsForTesting = false
    var diffStatsTextForTesting: String {
        let parts = [
            (additions ?? 0) > 0 ? "+\(additions!)" : nil,
            (deletions ?? 0) > 0 ? "-\(deletions!)" : nil,
        ].compactMap { $0 }
        return parts.joined(separator: " ")
    }
    private(set) var drawnNameRectForTesting: NSRect = .zero
}

final class GitBranchCell: DrawnSidebarCell {
    private var name = ""
    private var author = ""
    private var date = ""
    private var metadata = ""
    private var isCurrent = false

    func configure(branch: GitService.Branch) {
        name = branch.isCurrent ? "\(branch.name)  · current" : branch.name
        author = branch.author
        date = branch.createdAt
        metadata = "\(branch.author)  ·  \(branch.createdAt)"
        isCurrent = branch.isCurrent
        // No bubble: the row already says all of it, and one popping up over
        // the list as the pointer passes was in the way of the rows under it.
        // A screen reader still hears the whole of it.
        toolTip = nil
        exposeToAccessibility("Branch \(branch.name), \(metadata)")
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        // Switch and delete moved to the row's context menu, so the name has
        // the full width up to its metadata.
        SidebarCellDrawing.leadingAndTrailing(
            leading: name, leadingFont: Theme.uiFont(11),
            leadingColor: isCurrent ? Theme.cursor : Theme.foreground,
            trailing: author, trailingFont: Theme.uiFont(9.5),
            trailingColor: Theme.dimText, trailingPinned: date,
            in: NSRect(x: 8, y: 0, width: max(0, bounds.width - 16), height: bounds.height),
            leadingLineBreak: .byTruncatingMiddle)
    }

    var nameForTesting: String { name }
    var metadataForTesting: String { metadata }
}

/// Two-state tab strip with the same full-height selection treatment as the
/// editor's tabs. Native buttons preserve keyboard and VoiceOver behavior.
final class FlatPanelTabBar: NSView {
    override var isFlipped: Bool { true }
    var onChange: (() -> Void)?
    var selectedSegment = 0 { didSet { updateSelection() } }

    private var buttons: [FlatPanelTabButton] = []

    init(labels: [String]) {
        super.init(frame: .zero)
        buttons = labels.enumerated().map { index, label in
            let button = FlatPanelTabButton(title: label)
            button.setAccessibilityRole(.radioButton)
            button.onSelect = { [weak self] in self?.selectTab(index) }
            addSubview(button)
            return button
        }
        updateSelection()
    }
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        guard !buttons.isEmpty else { return }
        let width = bounds.width / CGFloat(buttons.count)
        for (index, button) in buttons.enumerated() {
            let minX = (CGFloat(index) * width).rounded()
            let maxX = (CGFloat(index + 1) * width).rounded()
            button.frame = NSRect(x: minX, y: 0, width: maxX - minX,
                                  height: bounds.height)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        Theme.barBackground.setFill()
        bounds.fill()
    }

    func setLabel(_ label: String, badge: String = "", forSegment index: Int) {
        guard buttons.indices.contains(index) else { return }
        buttons[index].title = label
        buttons[index].badge = badge
        buttons[index].needsDisplay = true
    }

    func refreshAppearance() {
        needsDisplay = true
        buttons.forEach { $0.needsDisplay = true }
    }

    func labelForTesting(at index: Int) -> String {
        buttons.indices.contains(index) ? buttons[index].title : ""
    }
    func badgeForTesting(at index: Int) -> String {
        buttons.indices.contains(index) ? buttons[index].badge : ""
    }

    private func updateSelection() {
        for (index, button) in buttons.enumerated() {
            button.isSelected = index == selectedSegment
        }
    }

    private func selectTab(_ index: Int) {
        guard index != selectedSegment else { return }
        selectedSegment = index
        onChange?()
    }
}

final class FlatPanelTabButton: NSView {
    override var isFlipped: Bool { true }
    var onSelect: (() -> Void)?
    var title: String {
        didSet { setAccessibilityLabel(accessibilityText); needsDisplay = true }
    }
    /// Count shown as a pill after the title. Empty hides it.
    var badge = "" {
        didSet {
            guard badge != oldValue else { return }
            setAccessibilityLabel(accessibilityText)
            needsDisplay = true
        }
    }
    private var accessibilityText: String { badge.isEmpty ? title : "\(title), \(badge)" }
    var isSelected = false {
        didSet {
            setAccessibilityValue(isSelected)
            needsDisplay = true
        }
    }

    init(title: String) {
        self.title = title
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityLabel(title)
        setAccessibilityValue(false)
    }
    required init?(coder: NSCoder) { fatalError() }

    override var acceptsFirstResponder: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        if isSelected {
            Theme.selectedControl.setFill()
            bounds.fill()
        }
        let font = Theme.uiFont(11)
        let ink = isSelected ? Theme.selectedControlText : Theme.dimText
        SidebarCellDrawing.attributedText(
            SidebarCellDrawing.labelWithBadge(
                title, badge: badge, font: font, colour: ink,
                badgeBackground: Theme.activeRow, badgeForeground: Theme.foreground,
                alignment: .center),
            in: bounds)
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        onSelect?()
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 36 || event.keyCode == 49 { // Return or Space
            onSelect?()
        } else {
            super.keyDown(with: event)
        }
    }

    override func accessibilityPerformPress() -> Bool {
        onSelect?()
        return true
    }
}

/// Thin animated progress band pinned to the commit editor's top border. It is
/// deliberately indeterminate because hooks and network pushes expose no useful
/// percentage through the Git CLI.
final class GitProgressShimmerView: NSView {
    private var timer: Timer?
    private var phase: CGFloat = 0

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        // The sweep deliberately starts and ends outside this view. AppKit
        // views do not otherwise promise to clip custom drawing to their own
        // bounds, so a narrow Projects column could paint into its neighbour.
        clipsToBounds = true
        setAccessibilityElement(true)
        setAccessibilityRole(.progressIndicator)
    }

    required init?(coder: NSCoder) { fatalError() }

    func start(label: String) {
        setAccessibilityLabel(label)
        isHidden = false
        guard timer == nil else { return }
        phase = 0
        let timer = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
            guard let self else { return }
            self.phase = (self.phase + 0.015).truncatingRemainder(dividingBy: 1)
            self.needsDisplay = true
        }
        self.timer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        isHidden = true
        needsDisplay = true
    }

    deinit { timer?.invalidate() }

    override func draw(_ dirtyRect: NSRect) {
        Theme.border.setFill()
        bounds.fill()
        let sweepWidth = max(48, bounds.width * 0.24)
        let travel = bounds.width + sweepWidth
        let x = -sweepWidth + travel * phase
        let colors = [
            Theme.cursor.withAlphaComponent(0),
            Theme.cursor.withAlphaComponent(0.95),
            Theme.cursor.withAlphaComponent(0),
        ]
        NSGradient(colors: colors)?.draw(
            in: NSRect(x: x, y: 0, width: sweepWidth, height: bounds.height), angle: 0)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }
}

/// Commit editor chrome with horizontal separators only; the content and hit
/// area run to both panel edges.
final class HorizontalBorderScrollView: NSScrollView {
    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        Theme.divider.setFill()
        NSRect(x: 0, y: 0, width: bounds.width, height: 1).fill()
        NSRect(x: 0, y: bounds.height - 1, width: bounds.width, height: 1).fill()
    }
}


/// Git-panel row: flat background, with the same active-file tint the file tree
/// uses for the document currently shown on the right.
/// The Git panel's list. Tracks the row under the pointer so rows can light up
/// like the file tree's, and hands right-clicks to the panel.
final class GitTableView: NSTableView, PointerHoverRefreshing {
    var contextMenuProvider: ((Int) -> NSMenu?)?
    /// Return does to the lit row what a click on it does.
    var onActivateRow: ((Int) -> Void)?
    var copyCommitID: (String) -> Void = { id in
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(id, forType: .string)
    }
    private var pressedCommit: (id: String, onTime: Bool)?
    private weak var hoveredTimeCell: GitCommitCell?
    private var hoverTrackingArea: NSTrackingArea?
    private(set) var hoveredRow = -1
    private lazy var hoverFollower = RowHoverFollower(host: self)
    /// The lit row was put there by ↑↓, not by the pointer: it stays until
    /// the pointer moves, rather than following wherever the pointer rests
    /// each time the list lays out.
    private var keysLitRow = false

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        guard hoverTrackingArea == nil else { return }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .mouseMoved, .activeInKeyWindow, .inVisibleRect],
            owner: self, userInfo: nil)
        addTrackingArea(area)
        hoverTrackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        keysLitRow = false
        updateHoveredRow(with: event)
    }

    /// A click on a row's action goes to the action. In a key window the
    /// list, not the cell, hears a click on a row's plain views, and without
    /// this it selected the row: discard and open showed the diff instead.
    override func mouseDown(with event: NSEvent) {
        hoveredTimeCell?.dismissDetails()
        pressedCommit = nil
        let point = convert(event.locationInWindow, from: nil)
        let row = self.row(at: point), column = self.column(at: point)
        let cell = row >= 0 && column >= 0
            ? view(atColumn: column, row: row, makeIfNecessary: false) : nil
        if let cell = cell as? GitFileActionCell, cell.performAction(at: event.locationInWindow) {
            return
        }
        // Track the time independently so its click never selects or folds
        // the row. Release elsewhere cancels the original press.
        if let cell = cell as? GitCommitCell {
            let onTime = cell.isTimeAction(at: cell.convert(point, from: self))
            pressedCommit = (cell.commitID, onTime)
            window?.makeFirstResponder(self)
            return
        }
        super.mouseDown(with: event)
    }

    override func mouseDragged(with event: NSEvent) {
        if pressedCommit == nil { super.mouseDragged(with: event) }
    }

    override func mouseUp(with event: NSEvent) {
        guard let press = pressedCommit else {
            super.mouseUp(with: event)
            return
        }
        pressedCommit = nil
        let point = convert(event.locationInWindow, from: nil)
        let row = self.row(at: point), column = self.column(at: point)
        guard row >= 0, column >= 0,
              let cell = view(atColumn: column, row: row, makeIfNecessary: false) as? GitCommitCell,
              cell.commitID == press.id,
              cell.isTimeAction(at: cell.convert(point, from: self)) == press.onTime else { return }
        if press.onTime {
            copyCommitID(press.id)
        } else {
            selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            onActivateRow?(row)
        }
    }

    func cancelCommitPress() { pressedCommit = nil }

    override func mouseMoved(with event: NSEvent) {
        keysLitRow = false
        updateHoveredRow(with: event)
    }
    override func mouseExited(with event: NSEvent) {
        updateTimeHover(cell: nil, point: nil)
        guard !keysLitRow else { return }
        setHoveredRow(-1)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            cancelCommitPress()
            updateTimeHover(cell: nil, point: nil)
            setHoveredRow(-1)
        }
    }

    // MARK: Keys
    //
    // One row is lit at a time, by the pointer or by the keys — as in a menu.
    // ↑↓ move it, Return acts on it. A list that shows its selection moves
    // the selection with it, so the two never light different rows.

    override func keyDown(with event: NSEvent) {
        let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
        guard modifiers.isEmpty else { return super.keyDown(with: event) }
        switch event.keyCode {
        case 125: moveLitRow(by: 1)        // ↓
        case 126: moveLitRow(by: -1)       // ↑
        case 36, 76:                       // Return, keypad Enter
            let row = hoveredRow >= 0 ? hoveredRow : selectedRow
            if row >= 0, row < numberOfRows, let onActivateRow {
                onActivateRow(row)
            } else {
                super.keyDown(with: event)
            }
        default:
            super.keyDown(with: event)
        }
    }

    private func moveLitRow(by step: Int) {
        guard numberOfRows > 0 else { return }
        let from = hoveredRow >= 0 ? hoveredRow : selectedRow
        let next = from < 0
            ? (step > 0 ? 0 : numberOfRows - 1)
            : min(max(from + step, 0), numberOfRows - 1)
        keysLitRow = true
        hoveredTimeCell?.dismissDetails()
        updateTimeHover(cell: nil, point: nil)
        setHoveredRow(next)
        if selectionHighlightStyle != .none {
            selectRowIndexes(IndexSet(integer: next), byExtendingSelection: false)
        }
        scrollRowToVisible(next)
    }

    func pressKeyForTesting(_ keyCode: UInt16) {
        guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                           timestamp: 0, windowNumber: window?.windowNumber ?? 0,
                                           context: nil, characters: "", charactersIgnoringModifiers: "",
                                           isARepeat: false, keyCode: keyCode) else { return }
        keyDown(with: event)
    }

    override func layout() {
        super.layout()
        refreshHoverState()
    }

    func refreshHoverState() {
        guard let window else {
            setHoveredRow(-1)
            return
        }
        if keysLitRow {
            // Rows may have come and gone under it; it stays where the keys
            // put it, within the list.
            setHoveredRow(min(hoveredRow, numberOfRows - 1))
            return
        }
        hover(at: convert(window.pointerLocation, from: nil))
    }

    private func updateHoveredRow(with event: NSEvent) {
        hover(at: convert(event.locationInWindow, from: nil))
        hoveredTimeCell?.scheduleDetails()
    }

    /// Nothing is lit by the pointer while a scroller is dragged: the rows it
    /// scrolls pass under the pointer, and each lit in turn as it went. Nor
    /// while a divider is lit, whose band lies over the rows' edge.
    private func hover(at point: NSPoint) {
        let row = !PuzzleScroller.isDragging && !DividerGrip.isLit(in: window)
            && visibleRect.contains(point) ? self.row(at: point) : -1
        setHoveredRow(row)
        let cell = row >= 0 ? view(atColumn: 0, row: row, makeIfNecessary: false) as? GitCommitCell : nil
        updateTimeHover(cell: cell, point: point)
    }

    private func updateTimeHover(cell: GitCommitCell?, point: NSPoint?) {
        if hoveredTimeCell !== cell {
            hoveredTimeCell?.scheduleDetailDismissal()
            hoveredTimeCell?.updateTimeHover(at: nil)
        }
        hoveredTimeCell = cell
        if let cell { cell.updateTimeHover(at: point.map { cell.convert($0, from: self) }) }
    }

    func setHoveredRowForTesting(_ row: Int) { setHoveredRow(row) }
    var hoverTargetRectForTesting: NSRect? { hoverFollower.targetRect }
    var displayedHoverRectForTesting: NSRect? { hoverFollower.displayedRect }
    var isHoverFlyingForTesting: Bool { hoverFollower.isFlyingForTesting }
    var hoverReduceMotionForTesting: Bool? {
        get { hoverFollower.reduceMotionForTesting }
        set { hoverFollower.reduceMotionForTesting = newValue }
    }
    func advanceHoverForTesting(elapsed: TimeInterval) {
        hoverFollower.advanceForTesting(elapsed: elapsed)
    }

    private func setHoveredRow(_ row: Int) {
        let next = row >= 0 && row < numberOfRows ? row : -1
        hoverFollower.setTarget(next >= 0 ? rect(ofRow: next) : nil)
        guard next != hoveredRow else { return }
        let previous = hoveredRow
        hoveredRow = next
        // `previous` was recorded when the list was longer. Asking for a row
        // that is gone raises, and this runs from `layout()`, where AppKit
        // turns an exception into a hard crash rather than letting it
        // propagate — so the row that is being let go needs the same bounds
        // check as the one being taken.
        for index in [previous, next] where index >= 0 && index < numberOfRows {
            (rowView(atRow: index, makeIfNecessary: false) as? GitRowView)?
                .isHovered = index == next
            // The row lights up, and the cell in it shows what it offers.
            (view(atColumn: 0, row: index, makeIfNecessary: false) as? RowHoverAware)?
                .isRowHovered = index == next
        }
    }

    /// Right-click targets the row under the pointer without selecting it.
    override func menu(for event: NSEvent) -> NSMenu? {
        let point = convert(event.locationInWindow, from: nil)
        let row = row(at: point)
        guard row >= 0 else { return nil }
        return contextMenuProvider?(row)
    }
}

final class GitRowView: FlatRowView {
    /// The row of the diff the open tab shows: framed, like the tree's.
    var isActiveFile = false {
        didSet { showsFrame = isActiveFile }
    }
    var isHovered = false {
        didSet {
            guard isHovered != oldValue else { return }
            needsDisplay = true
        }
    }
    /// One of the alternate rows of a striped list. Set with the row's index
    /// every time the list hands the view out; every list that stripes
    /// reloads whole, so no row keeps the parity of a place it has left.
    var isStriped = false {
        didSet {
            guard isStriped != oldValue else { return }
            needsDisplay = true
        }
    }

    override var ground: NSColor {
        return isStriped ? Theme.stripedRow : Theme.panelBackground
    }

    override var isHoverHighlighted: Bool { isHovered }
    override var showsPersistentSelection: Bool {
        isSelected && selectionHighlightStyle != .none
    }

    override var isEmphasized: Bool {
        get { false }        // never the blue system highlight
        set { }
    }
}

/// The keys that commit and push from wherever a commit message is typed:
/// ⌘↩ commits, ⇧⌘↩ pushes. Both the Git panel's box and the one-line field
/// over a project's changes read them here, so the two cannot drift apart.
enum CommitShortcut {
    case commit
    case push

    init?(_ event: NSEvent) {
        // Return, or the keypad's Enter.
        guard event.type == .keyDown, event.keyCode == 36 || event.keyCode == 76 else {
            return nil
        }
        // Only the keys a person holds down count: Caps Lock, or the keypad
        // flag Enter carries, must not turn ⌘↩ into something else.
        switch event.modifierFlags.intersection([.command, .shift, .option, .control]) {
        case [.command]: self = .commit
        case [.command, .shift]: self = .push
        default: return nil
        }
    }
}

/// The commit box. Two things a plain NSTextView does not do: show a hint while
/// it is empty, and treat ⌘↩ as "commit" the way every Git client does.
final class CommitMessageTextView: NSTextView {
    var placeholder = "" { didSet { needsDisplay = true } }
    var onCommitShortcut: (() -> Void)?
    /// ⇧⌘↩, the other half of the pair: commit with ⌘↩, push with shift.
    var onPushShortcut: (() -> Void)?
    /// Typing changes whether there is anything to commit.
    var onTextChange: (() -> Void)?

    override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
        needsDisplay = true
    }

    override func unmarkText() {
        super.unmarkText()
        needsDisplay = true
    }

    override func didChangeText() {
        super.didChangeText()
        needsDisplay = true
        onTextChange?()
    }

    /// Setting the text in code — clearing it after a commit — is not a user
    /// edit, so AppKit posts nothing. The panel still has to hear about it.
    override var string: String {
        get { super.string }
        set {
            super.string = newValue
            needsDisplay = true
            onTextChange?()
        }
    }

    override func keyDown(with event: NSEvent) {
        switch CommitShortcut(event) {
        case .commit?: onCommitShortcut?()
        case .push?: onPushShortcut?()
        case nil: super.keyDown(with: event)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard !hasMarkedText(), string.isEmpty, !placeholder.isEmpty else { return }
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font ?? Theme.uiFont(11),
            .foregroundColor: Theme.dimText,
        ]
        let origin = NSPoint(x: textContainerInset.width + 5,
                             y: textContainerInset.height)
        (placeholder as NSString).draw(at: origin, withAttributes: attributes)
    }
}
